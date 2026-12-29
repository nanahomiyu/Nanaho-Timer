package com.allbtimer.overlay

import android.os.Bundle
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.allbtimer.overlay.mascot.MascotTopic
import com.allbtimer.overlay.wizard.WIZARD_VERSION
import com.allbtimer.overlay.wizard.WizardAction
import com.allbtimer.overlay.wizard.WizardFlow
import com.allbtimer.overlay.wizard.WizardModel
import com.allbtimer.overlay.wizard.WizardSession
import com.allbtimer.overlay.wizard.WizardState
import com.allbtimer.overlay.wizard.WizardStep

/** The side effects of setup edits on the shared clock. */
interface SetupClockHooks {
    fun setOverlayFps(fps: Int)
    fun setCalibrationMs(ms: Long)
    fun setSyncRegion(region: String)
    /** False when a manual round is already queued or running. */
    fun requestResync(): Boolean

    companion object {
        val Shared = object : SetupClockHooks {
            override fun setOverlayFps(fps: Int) = SharedRemoteClock.setOverlayFps(fps)
            override fun setCalibrationMs(ms: Long) = SharedRemoteClock.setCalibrationMs(ms)
            override fun setSyncRegion(region: String) = SharedRemoteClock.setSyncRegion(region)
            override fun requestResync() = SharedRemoteClock.requestImmediateResync()
        }
    }
}

/** One editable offset row: its text stays local until it parses. */
@Immutable
data class OffsetRow(val key: Int, val text: String)

/** What a row's text means: empty, a valid offset, or invalid. */
@Immutable
sealed class OffsetParse {
    object Empty : OffsetParse()
    object Invalid : OffsetParse()
    data class Value(val ms: Long) : OffsetParse()

    companion object {
        private val PATTERN = Regex("^[-+]?\\d+$")

        /** The desktop `parseOffset`: signed whole milliseconds within ±1 h. */
        fun of(raw: String): OffsetParse {
            val text = raw.trim()
            if (text.isEmpty()) return Empty
            if (!PATTERN.matches(text)) return Invalid
            val ms = text.toLongOrNull() ?: return Invalid
            if (ms < -SessionTimeline.OFFSET_MS_LIMIT_MS || ms > SessionTimeline.OFFSET_MS_LIMIT_MS) return Invalid
            return Value(ms)
        }
    }
}

/**
 * Every setting of the setup screen, persisted and published live as it is
 * edited (the desktop setup's model: no "save" step). Edits reach a running
 * overlay through the in-process buses ([OverlayOffsetsBus],
 * [OverlayBattleTimeBus], [OverlayScaleBus], [OverlayShowMsBus],
 * [OverlayLookBus], [OverlayPositionBus]); the prefs stay the source of
 * truth. Compose state, so the screen recomposes only where a value is read;
 * [Stable] (every public value is snapshot state), so a card taking only the
 * state skips when the screen above it recomposes.
 */
@Stable
class SetupState(
    private val store: ConfigStore,
    private val clock: SetupClockHooks = SetupClockHooks.Shared,
) {
    private val saved = store.load()
    private val split = runCatching { SessionTimeline.splitBattleTime(saved.battleTime) }
        .getOrElse { SessionTimeline.splitBattleTime(SessionTimeline.defaultBattleTime()) }

    /**
     * The user changed a topic's setting (her first-use intros, mascot/MascotTopic); set by her
     * stage. Told once the edit is stored, never by a drag in progress: one let
     * go where it began, or cancelled, changed nothing.
     */
    var onUse: (MascotTopic) -> Unit = {}

    /** A key down before the window has it (MainActivity.dispatchKeyEvent): true when it was a setup shortcut ([setupShortcut]); set by the setup page. */
    var onShortcutKey: ((android.view.KeyEvent) -> Boolean)? = null

    var hour by mutableStateOf(split.first)
        private set
    var minute by mutableStateOf(split.second)
        private set
    var meridiem by mutableStateOf(split.third)
        private set

    var advanced by mutableStateOf(saved.advancedModeEnabled)
        private set

    // The offsets last stored: an invalid row keeps them (a battle-time or
    // advanced-mode edit is still saved, and never wipes the list).
    private var storedOffsets: List<Long> = saved.offsetsMs
    private var keySeq = 0
    val offsetRows = mutableStateListOf<OffsetRow>().apply {
        saved.offsetsMs.take(SessionTimeline.MAX_OFFSETS).forEach { add(OffsetRow(++keySeq, it.toString())) }
        // The desktop editor opens with two rows to type into.
        while (size < 2) add(OffsetRow(++keySeq, ""))
    }
    var offsetLayout by mutableStateOf(store.offsetLayout)
        private set
    var offsetTags by mutableStateOf(store.offsetTags)
        private set

    var overlayLook by mutableStateOf(store.overlayLook)
        private set
    private var savedOverlayLook = overlayLook
    var fullscreenLook by mutableStateOf(store.fullscreenLook)
        private set

    var scale by mutableStateOf(store.overlayScale.toFloat())
        private set
    var fps by mutableStateOf(store.overlayFps)
        private set
    var showMs by mutableStateOf(store.showMs)
        private set
    var calibrationMs by mutableStateOf(store.calibrationMs)
        private set
    var syncRegion by mutableStateOf(store.syncRegion)
        private set
    var themeMode by mutableStateOf(store.themeMode)
        private set

    var locked by mutableStateOf(store.overlayLocked)
        private set
    /** Saved overlay positions (core fractions), one per orientation; null = that orientation's default. */
    var positionLandscape by mutableStateOf(store.overlayPosition(landscape = true))
        private set
    var positionPortrait by mutableStateOf(store.overlayPosition(landscape = false))
        private set

    // ------------------------------------------------------------ battle time

    val battleTime: String?
        get() = runCatching { SessionTimeline.composeBattleTime(hour, minute, meridiem) }.getOrNull()

    fun setBattle(hour: String = this.hour, minute: String = this.minute, meridiem: String = this.meridiem) {
        if (hour == this.hour && minute == this.minute && meridiem == this.meridiem) return
        val composed = runCatching { SessionTimeline.composeBattleTime(hour, minute, meridiem) }.getOrNull()
        val changed = composed != null && composed != battleTime
        this.hour = hour
        this.minute = minute
        this.meridiem = meridiem
        // A combination that does not compose keeps the overlay on its last good time.
        if (composed == null) return
        OverlayBattleTimeBus.publish(composed)
        persistTimer()
        if (changed) onUse(MascotTopic.BATTLE_TIME)
    }

    // ---------------------------------------------------------------- offsets

    fun parse(row: OffsetRow): OffsetParse = OffsetParse.of(row.text)

    /** Every row parsed (empty rows skipped), or null while any row is invalid. */
    fun parsedOffsets(): List<Long>? {
        val out = mutableListOf<Long>()
        for (row in offsetRows) {
            when (val p = parse(row)) {
                OffsetParse.Empty -> Unit
                OffsetParse.Invalid -> return null
                is OffsetParse.Value -> out.add(p.ms)
            }
        }
        return out.take(SessionTimeline.MAX_OFFSETS)
    }

    val anyOffsetInvalid: Boolean get() = offsetRows.any { parse(it) == OffsetParse.Invalid }

    /** What the live surfaces show: nothing with advanced mode off. */
    fun effectiveOffsets(): List<Long>? =
        if (!advanced) emptyList() else parsedOffsets()?.let { list -> SessionTimeline.sanitizeOffsets(list) }

    /**
     * What the previews draw: the last valid offsets. While a row is not a number they stay, as the
     * running overlay's do.
     */
    var shownOffsets by mutableStateOf(effectiveOffsets() ?: SessionTimeline.sanitizeOffsets(storedOffsets))
        private set

    private fun showOffsets(offsets: List<Long>) {
        shownOffsets = offsets
        OverlayOffsetsBus.publish(offsets)
    }

    fun setAdvancedEnabled(value: Boolean) {
        val changed = value != advanced
        // Turned on with nothing to fill in: the two rows a fresh editor opens with.
        if (!advanced && value) while (offsetRows.size < 2) offsetRows.add(OffsetRow(++keySeq, ""))
        advanced = value
        publishOffsets()
        if (changed && value) onUse(MascotTopic.ADVANCED)
    }

    fun setOffsetText(key: Int, text: String) {
        typeOffset(key, text)
        persistTimer()
    }

    /** An offset being typed: live on a running overlay, stored when its field is left ([storeOffsets]). */
    fun typeOffset(key: Int, text: String) {
        if (!rewrite(key, text)) return
        effectiveOffsets()?.let(::showOffsets)
    }

    /** What was typed is taken back: the overlay shows the stored offsets again, also beside another invalid row. */
    fun restoreOffset(key: Int, text: String) {
        if (rewrite(key, text)) showOffsets(effectiveOffsets() ?: SessionTimeline.sanitizeOffsets(storedOffsets))
    }

    fun storeOffsets() = persistTimer()

    private fun rewrite(key: Int, text: String): Boolean {
        val i = offsetRows.indexOfFirst { it.key == key }
        if (i >= 0) offsetRows[i] = offsetRows[i].copy(text = text)
        return i >= 0
    }

    val canAddOffset: Boolean get() = offsetRows.size < SessionTimeline.MAX_OFFSETS

    /** Adds an empty row and returns its key (null at the limit). */
    fun addOffset(): Int? {
        if (!canAddOffset) return null
        val row = OffsetRow(++keySeq, "")
        offsetRows.add(row)
        return row.key
    }

    fun removeOffset(key: Int) {
        offsetRows.removeAll { it.key == key }
        publishOffsets()
    }

    /**
     * Live to a running overlay and persisted. An invalid row publishes
     * nothing (the overlay keeps its last good readouts) and stores the
     * other settings with the last stored offsets.
     */
    private fun publishOffsets() {
        effectiveOffsets()?.let(::showOffsets)
        persistTimer()
    }

    private fun persistTimer() {
        val battle = battleTime ?: return
        val offsets = parsedOffsets() ?: storedOffsets
        val changed = advanced && offsets != storedOffsets
        storedOffsets = offsets
        store.save(TimerConfig(battleTime = battle, advancedModeEnabled = advanced, offsetsMs = offsets))
        if (changed) onUse(MascotTopic.ADVANCED)
    }

    /** The invalid row that stopped an exit or a launch: the editor reveals and focuses it. */
    var offsetStop by mutableStateOf<Int?>(null)
        private set

    /**
     * Whether the offsets can be left or launched. An invalid number stops it and is pointed at
     * ([offsetStop]): dropping it in silence would start a timer without the readout its user
     * typed. With advanced mode off nothing draws the rows, so a draft just waits.
     */
    fun offsetsSettled(): Boolean {
        val row = if (advanced) offsetRows.firstOrNull { parse(it) == OffsetParse.Invalid && !offsetIsPendingSign(it.text) } else null
        if (row != null) offsetStop = row.key
        return row == null
    }

    fun offsetStopShown() {
        offsetStop = null
    }

    /** Keep drafts while typing, including across rotation. On leaving the editor drop the
     * rows with no number in them, then save and publish the rest in their original order. */
    fun finishOffsetEditing() {
        if (offsetRows.removeAll { it.text.isBlank() || offsetIsPendingSign(it.text) }) publishOffsets() else storeOffsets()
    }

    /** Null while the battle time or an offset is not valid. */
    fun launchConfig(): TimerConfig? {
        val battle = battleTime ?: return null
        if (!offsetsSettled()) return null
        // The surfaces read the stored settings: a number still in its field counts.
        if (advanced && anyOffsetInvalid) finishOffsetEditing() else storeOffsets()
        return TimerConfig(battleTime = battle, advancedModeEnabled = advanced, offsetsMs = parsedOffsets() ?: storedOffsets)
    }

    fun setLayout(value: Int) {
        val before = offsetLayout
        store.offsetLayout = value
        offsetLayout = store.offsetLayout
        OverlayLookBus.changed()
        if (advanced && offsetLayout != before) onUse(MascotTopic.ADVANCED)
    }

    fun setTags(value: Int) {
        val before = offsetTags
        store.offsetTags = value
        offsetTags = store.offsetTags
        OverlayLookBus.changed()
        if (advanced && offsetTags != before) onUse(MascotTopic.ADVANCED)
    }

    // ------------------------------------------------------------------- look

    fun look(surface: Int): Customization.SurfaceLook =
        if (surface == Customization.SURFACE_FULLSCREEN) fullscreenLook else overlayLook

    /**
     * A look edit. [commit] false is a drag under way (or its undo): the preview and a running
     * overlay follow it, nothing is stored. True stores it (sanitized by the core).
     */
    fun setLook(surface: Int, look: Customization.SurfaceLook, commit: Boolean) {
        val next = if (commit) look.sanitized() else look
        if (surface == Customization.SURFACE_FULLSCREEN) fullscreenLook = next else overlayLook = next
        if (!commit) {
            if (surface != Customization.SURFACE_FULLSCREEN) OverlayLookBus.draft(next.takeUnless { it == savedOverlayLook })
            return
        }
        // Against the stored look: the previews of a drag have already moved the shown one.
        val changed = next != if (surface == Customization.SURFACE_FULLSCREEN) store.fullscreenLook else store.overlayLook
        if (surface == Customization.SURFACE_FULLSCREEN) {
            store.fullscreenLook = next
            fullscreenLook = store.fullscreenLook
        } else {
            store.overlayLook = next
            overlayLook = store.overlayLook
            savedOverlayLook = overlayLook
            OverlayLookBus.draft(null)
            OverlayLookBus.changed()
        }
        if (changed) onUse(MascotTopic.LOOK)
    }

    // ---------------------------------------------------------------- display

    fun previewScale(value: Float) {
        scale = value
        OverlayScaleBus.publish(Math.round(value))
    }

    /** Keep the slider's fractional drag when its own rounded value comes back. */
    fun adoptScale(percent: Int) {
        if (Math.round(scale) != percent) scale = percent.toFloat()
    }

    fun commitScale() {
        val changed = store.overlayScale != Math.round(scale)
        store.overlayScale = Math.round(scale)
        if (changed) onUse(MascotTopic.SIZE)
    }

    /** A drag that ended without a lift ([SliderEdit]): back to the stored size. */
    fun dropScale() {
        if (Math.round(scale) != store.overlayScale) previewScale(store.overlayScale.toFloat())
    }

    fun setFrameRate(value: Int) {
        val clean = SessionTimeline.sanitizeOverlayFps(value)
        if (clean == fps) return
        fps = clean
        clock.setOverlayFps(clean)
        store.overlayFps = clean
        onUse(MascotTopic.FPS)
    }

    fun setShowMilliseconds(value: Boolean) {
        val changed = showMs != value
        showMs = value
        store.showMs = value
        OverlayShowMsBus.publish(value)
        if (changed && !value) onUse(MascotTopic.SHOW_MS)
    }

    fun previewCalibration(value: Long) {
        calibrationMs = value
        clock.setCalibrationMs(value)
    }

    fun commitCalibration() {
        val changed = store.calibrationMs != calibrationMs
        store.calibrationMs = calibrationMs
        if (changed) onUse(MascotTopic.CALIBRATION)
    }

    /** As [dropScale]: the shared clock never keeps a calibration that was not stored. */
    fun dropCalibration() {
        if (calibrationMs != store.calibrationMs) previewCalibration(store.calibrationMs)
    }

    fun resetCalibration() {
        if (calibrationMs != 0L) clock.setCalibrationMs(0L)
        calibrationMs = 0L
        commitCalibration()
    }

    fun setRegion(value: String) {
        val changed = syncRegion != SyncRegion.sanitize(value)
        syncRegion = value
        store.syncRegion = value
        clock.setSyncRegion(value)
        if (changed) onUse(MascotTopic.REGION)
    }

    fun resync() {
        if (clock.requestResync()) onUse(MascotTopic.RESYNC)
    }

    fun setTheme(value: String) {
        themeMode = value
        store.themeMode = value
    }

    /** Every setting as it stands: whether anything differs in the end, whatever happened in between. */
    fun settings(): List<Any?> = listOf(
        battleTime, advanced, parsedOffsets() ?: storedOffsets, offsetLayout, offsetTags, overlayLook, fullscreenLook,
        scale, fps, showMs, calibrationMs, syncRegion, themeMode, locked, positionLandscape, positionPortrait, rhythm.toList(),
    )

    // ---------------------------------------------------------- overlay place

    fun setLockedPosition(value: Boolean) {
        locked = value
        store.overlayLocked = value
        store.overlayPadHidden = false
        OverlayPositionBus.setPadHidden(false)
        OverlayPositionBus.setLocked(value)
    }

    fun position(landscape: Boolean): Pair<Int, Int>? = if (landscape) positionLandscape else positionPortrait

    // The place moved by a hold or a drag and not stored yet (see commitPosition), the stored one
    // it left, and whether it stands on that one again.
    private var pendingPosition: OverlayPositionBus.PositionDraft? = null
    private var positionBefore: Pair<Int, Int>? = null
    private var pendingAtStored = false

    /** The stored place of an orientation, whatever a drag shows now. */
    fun storedPosition(landscape: Boolean): Pair<Int, Int>? =
        if (pendingPosition?.landscape == landscape) positionBefore else position(landscape)

    /** Stores one orientation's position; a running overlay in that orientation moves at once. */
    fun setPosition(landscape: Boolean, fractions: Pair<Int, Int>, atStored: Boolean = false) {
        movePosition(landscape, fractions, atStored)
        commitPosition()
    }

    /**
     * Moves one orientation's position live (the card, and a running overlay in that
     * orientation through [OverlayPositionBus.draft]) without storing it: a held arrow
     * steps up to 60 times a second. [commitPosition] stores it. [atStored]: these fractions are
     * the stored place's own pixel (the default has none to compare).
     */
    fun movePosition(landscape: Boolean, fractions: Pair<Int, Int>, atStored: Boolean = false) {
        if (pendingPosition?.landscape == !landscape) commitPosition()
        if (fractions == position(landscape)) return
        if (pendingPosition == null) positionBefore = position(landscape)
        pendingAtStored = atStored || fractions == positionBefore
        if (landscape) positionLandscape = fractions else positionPortrait = fractions
        val draft = OverlayPositionBus.PositionDraft(landscape, fractions)
        pendingPosition = draft
        OverlayPositionBus.draft(draft)
    }

    /**
     * Stores the moved position, once (release, the screen stopping); nothing when none is pending
     * or it was brought back to where it started.
     */
    fun commitPosition() {
        val draft = pendingPosition ?: return
        pendingPosition = null
        if (!pendingAtStored) store.setOverlayPosition(draft.landscape, draft.fractions)
        else if (draft.landscape) positionLandscape = positionBefore else positionPortrait = positionBefore
        OverlayPositionBus.draft(null)
        OverlayPositionBus.positionChanged()
    }

    /** A drag that ended without a lift: back to the stored place, on a running overlay too. */
    fun dropPosition() {
        if (pendingPosition == null) return
        pendingPosition = null
        reloadPositions()
        OverlayPositionBus.draft(null)
        OverlayPositionBus.positionChanged()
    }

    /** One orientation back to its default; the other keeps its place. */
    fun resetPosition(landscape: Boolean) {
        if (pendingPosition?.landscape == landscape) {
            pendingPosition = null
            OverlayPositionBus.draft(null)
        }
        store.resetOverlayPosition(landscape)
        reloadPositions()
        OverlayPositionBus.positionChanged()
    }

    /** Re-reads both positions (a drag, the in-game pad, a notification reset, practice). */
    fun reloadPositions() {
        positionLandscape = store.overlayPosition(landscape = true)
        positionPortrait = store.overlayPosition(landscape = false)
        // A hold in progress keeps its place (another edit's bump can arrive during it).
        pendingPosition?.let {
            positionBefore = position(it.landscape)
            pendingAtStored = it.fractions == positionBefore
            if (it.landscape) positionLandscape = it.fractions else positionPortrait = it.fractions
        }
    }

    /** The lock as changed on the overlay side (notification action, the in-game pad). */
    fun adoptLocked(value: Boolean) {
        locked = value
    }

    /** Refresh only settings practice can edit. Keep in-progress battle and offset fields. */
    fun refreshAfterPractice() {
        val savedRhythm = store.rhythm
        if (!savedRhythm.contentEquals(rhythm)) rhythm = savedRhythm
        calibrationMs = store.calibrationMs
        adoptScale(store.overlayScale)
        reloadPositions()
    }

    /** Rhythm aids: the sanitized packed config (a new array per edit, never mutated). */
    var rhythm by mutableStateOf(store.rhythm)
        private set

    private var rhythmDraft by mutableStateOf<IntArray?>(null)

    /** What the setup preview draws: the edit under the finger, else the stored config. */
    val shownRhythm: IntArray get() = rhythmDraft ?: rhythm

    /** A drag in progress: the preview and a running overlay follow it, nothing is stored (null: it ended). */
    fun previewRhythm(next: IntArray?) {
        rhythmDraft = next?.let(Customization::rhythmSanitize)?.takeUnless { it.contentEquals(rhythm) }
        OverlayRhythmBus.draft(rhythmDraft)
    }

    /** Store a rhythm edit (core-sanitized) and redraw a running overlay. */
    fun editRhythm(next: IntArray) {
        rhythmDraft = null
        val clean = Customization.rhythmSanitize(next)
        if (clean.contentEquals(rhythm)) return OverlayRhythmBus.draft(null)
        rhythm = clean
        OverlayRhythmBus.save(store, clean)
        OverlayRhythmBus.draft(null)
        onUse(MascotTopic.RHYTHM)
    }

    // ----------------------------------------------------------------- wizard

    /** The first-run wizard while it is open (it takes the screen's place), else null. */
    var wizard by mutableStateOf<WizardSession?>(null)
        private set

    /** Bumped when the wizard closes: the setup screen returns focus to its reopen button. */
    var wizardClosed by mutableStateOf(0)
        private set

    /** On launch: opens the wizard while no finished version is stored (a 1.2.x config gets the short walk). */
    fun autoOpenWizard() {
        if (wizard != null || !WizardModel.due(store.wizardSeen)) return
        val flow = if (store.wizardUpgrade) WizardFlow.UPGRADE else WizardFlow.NEW
        wizard = WizardSession(WizardState(flow, 0), WizardSession.nextRun(), manual = false)
    }

    /** The setup screen's reopen button: always the full walk. */
    fun openWizard() {
        wizard = WizardSession(WizardState(WizardFlow.NEW, 0), WizardSession.nextRun(), manual = true)
    }

    /** Next / Back; Next on the last page closes it. */
    fun moveWizard(action: WizardAction) {
        val w = wizard ?: return
        val next = WizardModel.move(w.state, action) ?: return closeWizard()
        if (!leaveOffsets(w)) return
        wizard = w.copy(state = next)
    }

    /** Skip, Done or Start: the version is stored, so it never opens on its own again. */
    fun closeWizard() {
        val w = wizard ?: return
        if (!leaveOffsets(w)) return
        store.wizardSeen = WIZARD_VERSION
        wizard = null
        wizardClosed++
    }

    /** The offsets page keeps its user until every number on it is valid. */
    private fun leaveOffsets(w: WizardSession): Boolean {
        if (WizardModel.stepAt(w.state) != WizardStep.OFFSETS) return true
        if (!offsetsSettled()) return false
        // Off, the page never showed the rows: they wait for the switch.
        if (advanced) finishOffsetEditing()
        return true
    }

    // --------------------------------------------------- recreation (locale)

    /** Unsaved offset text and the open wizard survive an Activity recreation (a locale switch). */
    fun save(out: Bundle) {
        out.putStringArrayList(KEY_ROWS, ArrayList(offsetRows.map { it.text }))
        out.putIntArray(KEY_ROW_KEYS, offsetRows.map { it.key }.toIntArray())
        out.putBoolean(KEY_WIZARD_SAVED, true)
        wizard?.let { w ->
            out.putString(KEY_WIZARD_FLOW, w.state.flow.name)
            out.putInt(KEY_WIZARD_INDEX, w.state.index)
            out.putInt(KEY_WIZARD_RUN, w.run)
            out.putBoolean(KEY_WIZARD_MANUAL, w.manual)
        }
    }

    fun restore(from: Bundle?) {
        if (from == null) {
            // A screen opened anew without the number a closed one refused: a timer still showing
            // what was typed on the way there goes back to the stored offsets, as the preview does.
            if (OverlayOffsetsBus.offsets.value != null) showOffsets(shownOffsets)
            return
        }
        if (from.getBoolean(KEY_WIZARD_SAVED)) {
            val flow = from.getString(KEY_WIZARD_FLOW)?.let { f -> WizardFlow.entries.firstOrNull { it.name == f } }
            wizard = flow?.let {
                WizardSession(WizardState(it, from.getInt(KEY_WIZARD_INDEX)), from.getInt(KEY_WIZARD_RUN), from.getBoolean(KEY_WIZARD_MANUAL))
            }
        }
        val rows = from.getStringArrayList(KEY_ROWS) ?: return
        val keys = from.getIntArray(KEY_ROW_KEYS)
        offsetRows.clear()
        rows.take(SessionTimeline.MAX_OFFSETS).forEachIndexed { i, text -> offsetRows.add(OffsetRow(keys?.getOrNull(i) ?: ++keySeq, text)) }
        keySeq = maxOf(keySeq, offsetRows.maxOfOrNull { it.key } ?: 0)
        // Beside a refused number: what a running timer shows, else (a new process) the stored ones.
        shownOffsets = effectiveOffsets() ?: OverlayOffsetsBus.offsets.value ?: shownOffsets
    }

    private companion object {
        const val KEY_ROWS = "setup.offsetRows"
        const val KEY_ROW_KEYS = "setup.offsetRowKeys"
        const val KEY_WIZARD_SAVED = "setup.wizard"
        const val KEY_WIZARD_FLOW = "setup.wizard.flow"
        const val KEY_WIZARD_INDEX = "setup.wizard.index"
        const val KEY_WIZARD_RUN = "setup.wizard.run"
        const val KEY_WIZARD_MANUAL = "setup.wizard.manual"
    }
}
