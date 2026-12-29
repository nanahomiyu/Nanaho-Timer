package com.allbtimer.overlay.wizard

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.allbtimer.overlay.ActionButton
import com.allbtimer.overlay.AdvancedCard
import com.allbtimer.overlay.AidGlyph
import com.allbtimer.overlay.AIDS
import com.allbtimer.overlay.Aid
import com.allbtimer.overlay.BattleCard
import com.allbtimer.overlay.ButtonIcon
import com.allbtimer.overlay.ButtonKind
import com.allbtimer.overlay.CardInset
import com.allbtimer.overlay.ClockStatus
import com.allbtimer.overlay.Customization
import com.allbtimer.overlay.DisplayPreview
import com.allbtimer.overlay.FieldLabel
import com.allbtimer.overlay.FrameRateRow
import com.allbtimer.overlay.Hint
import com.allbtimer.overlay.LANGUAGE_OPTIONS
import com.allbtimer.overlay.LocalSetupMotion
import com.allbtimer.overlay.LookEditor
import com.allbtimer.overlay.R
import com.allbtimer.overlay.Resync
import com.allbtimer.overlay.RowDivider
import com.allbtimer.overlay.RowIcon
import com.allbtimer.overlay.RowLabel
import com.allbtimer.overlay.Segmented
import com.allbtimer.overlay.SwitchRow
import com.allbtimer.overlay.ThemeSwitch
import com.allbtimer.overlay.SetupCard
import com.allbtimer.overlay.SetupState
import com.allbtimer.overlay.SyncState
import com.allbtimer.overlay.ShowMsRow
import com.allbtimer.overlay.SizeControl
import com.allbtimer.overlay.StatusBody
import com.allbtimer.overlay.SyncChip
import com.allbtimer.overlay.Tiles
import com.allbtimer.overlay.UiFonts
import com.allbtimer.overlay.lookSummary
import com.allbtimer.overlay.liveZoneLabel
import com.allbtimer.overlay.mascot.GuideFigure
import com.allbtimer.overlay.mascot.GuideTalk
import com.allbtimer.overlay.mascot.Talk
import com.allbtimer.overlay.mascot.mascotFigureWanted
import com.allbtimer.overlay.mascot.mascotVoiceOn
import com.allbtimer.overlay.mascot.rememberGuideStage
import com.allbtimer.overlay.WindowSection
import com.allbtimer.overlay.rhythmSummary
import com.allbtimer.overlay.setAid
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import java.time.ZoneId
import com.allbtimer.overlay.Customization.Rhythm as Rh

/*
 * The first-run setup wizard on Android (the desktop ui/src/app/wizard/Wizard.tsx):
 * it takes the setup screen's place while open, so the screen's live leaves and
 * her corner are gone meanwhile, and nothing of it is left once it closes. Every
 * control writes through the setup screen's own setters ([SetupState]); the
 * wizard keeps no settings of its own. Closing it any way (Skip, Back on the
 * first page, Done, Start) stores WIZARD_VERSION. Steps and flows: [WizardModel].
 *
 * Nanaho guides every page ([Guide], her figure [GuideFigure]); without her assets
 * or with her hidden it is the same pages with the bubble alone. Her bubble types
 * each step's line; the welcome alone is voiced, by the short cue its staging record
 * names ([com.allbtimer.overlay.mascot.GuideStage]).
 */

/** What the wizard needs from the screen around it. */
class WizardEnv(
    val clock: Flow<Long>,
    val zone: ZoneId,
    val status: () -> ClockStatus,
    val overlayActive: Boolean,
    val fixedNowMs: Long? = null,
    /** Her figure may guide when enabled. */
    val mascot: Boolean = true,
)

/** What the wizard asks the screen to do. */
@Immutable
class WizardActions(
    val onLocale: (String) -> Unit,
    val onTheme: (String) -> Unit,
    /** The wizard is done; start the floating timer (the screen's own flow, its permission prompt included). */
    val onStart: () -> Unit,
    /** The wizard is done; open the full-screen timer. */
    val onFullscreen: () -> Unit,
)

@Composable
fun Wizard(state: SetupState, session: WizardSession, localeTag: String, env: WizardEnv, actions: WizardActions, host: WizardHost = WizardHost.ANDROID) {
    val flow = session.state.flow
    val steps = WizardModel.steps(flow)
    val step = WizardModel.stepAt(session.state)
    val index = session.state.index.coerceIn(0, steps.size - 1)
    val last = index == steps.size - 1
    val reduced = LocalSetupMotion.current.reduced
    var lookSurface by rememberSaveable(session.run) { mutableStateOf(Customization.SURFACE_OVERLAY) }
    // System Back: the previous page, or Skip on the first (the desktop's Escape).
    // The page is read when Back comes, never captured (the handler swaps its lambda only on recomposition).
    BackHandler { if ((state.wizard?.state?.index ?: 0) > 0) state.moveWizard(WizardAction.BACK) else state.closeWizard() }

    val wanted = env.mascot && mascotFigureWanted()
    val stage = if (wanted) rememberGuideStage() else null
    // With the floating timer up she stays beside the guide (only the screen out of sight pauses her).
    val shown = stage?.assets != null
    // While her assets load the page keeps her room and her line, so nothing under the bubble
    // moves when she appears (a tap in those seconds landed on the control that slid in).
    val room = GuideLayout.keepsHerRoom(stage != null, shown, stage?.assetsLoadEnded == true)
    val lineKey = WizardModel.lineKey(step, host, flow)
    val line = stringResource(lineRes(if (step == WizardStep.WELCOME && !room) "wizard_welcome_line_plain" else lineKey))
    val running = env.overlayActive && step == WizardStep.DONE && flow == WizardFlow.NEW
    val lineText = if (running) WizardModel.lineWithoutStart(line) else line

    // Her line types out beside her figure; alone, or with reduced motion, it shows at once.
    // The first line waits for her a moment while she loads, blank: shown whole first, it
    // flashed and then typed itself again once she stood there.
    val typing = remember(session.run) { GuideTyping() }
    var waited by remember(session.run) { mutableStateOf(false) }
    val held = room && !shown && !waited && !reduced
    if (held) LaunchedEffect(session.run) {
        delay(FIGURE_WAIT_MS)
        waited = true
    }
    typing.follow(lineText, held)
    val typed = room && !reduced
    val talk = if (shown && typed) GuideTalk(Talk.length(lineText), typing.at) else null
    SideEffect { stage?.guide?.talk = talk }

    val voiceOn = mascotVoiceOn()
    val figure = if (shown && stage != null) {
        GuideFigureSlot { h -> GuideFigure(stage, h, session.run, step.id, lineKey, voiceOn) }
    } else if (room) {
        GuideFigureSlot { }
    } else null

    Guide(
        page = step.id,
        stepIndex = index,
        stepCount = steps.size,
        stepLabel = stringResource(R.string.wizard_step_of, index + 1, steps.size),
        title = stringResource(titleRes(step)),
        line = lineText,
        speaker = stringResource(R.string.wizard_guide_name),
        figure = figure,
        typing = if (typed) typing else null,
        back = if (index > 0) GuideAction(stringResource(R.string.wizard_back), { state.moveWizard(WizardAction.BACK) }) else null,
        next = GuideAction(
            stringResource(if (last) R.string.wizard_finish else R.string.wizard_next),
            { state.moveWizard(WizardAction.NEXT) },
            // The done page's own Start is the main action; Done only closes.
            quiet = step == WizardStep.DONE && !env.overlayActive,
        ),
        skip = if (last) null else GuideAction(stringResource(R.string.wizard_skip), state::closeWizard),
        localeTag = localeTag,
    ) { wide ->
        when (step) {
            WizardStep.WELCOME -> Welcome(state, localeTag, actions)
            WizardStep.WHATSNEW -> WhatsNew(state, host, localeTag)
            WizardStep.BATTLE -> {
                BattleCard(state)
                Hint(stringResource(R.string.current_timezone) + ": " + liveZoneLabel(env.zone, env.clock), Modifier.padding(horizontal = 4.dp))
            }
            WizardStep.SYNC -> SyncPage(env, wide, localeTag)
            WizardStep.SURFACE -> SetupCard(hasPreview = true) {
                var dragging by remember { mutableStateOf(false) }
                DisplayPreview(state, env.clock, env.fixedNowMs, Customization.SURFACE_OVERLAY, dragging = dragging)
                Spacer(Modifier.height(14.dp))
                SizeControl(state) { dragging = it }
                Spacer(Modifier.height(16.dp))
                FrameRateRow(state, phrased(stringResource(R.string.wizard_fps_hint), localeTag))
                Spacer(Modifier.height(4.dp))
                ShowMsRow(state)
            }
            WizardStep.LOOK -> LookPage(state, env, lookSurface) { lookSurface = it }
            WizardStep.OFFSETS -> AdvancedCard(state, env.clock, env.zone, wide) {
                DisplayPreview(state, env.clock, env.fixedNowMs, Customization.SURFACE_OVERLAY, dragging = false)
                Spacer(Modifier.height(14.dp))
            }
            WizardStep.RHYTHM -> RhythmPage(state, env, localeTag)
            WizardStep.DONE -> DonePage(state, env, actions, actionsFirst = room && !wide)
        }
    }
}

// --------------------------------------------------------------------- pages

@Composable
private fun Welcome(state: SetupState, localeTag: String, actions: WizardActions) {
    val context = LocalContext.current
    SetupCard {
        val languages = stringResource(R.string.language_menu_title)
        RowLabel(languages)
        Spacer(Modifier.height(10.dp))
        // Each endonym in its own face, on one line even at large type.
        val faces = remember(context) { LANGUAGE_OPTIONS.map { UiFonts.family(context, it.tag) } }
        BoxWithConstraints {
            Segmented(
                options = LANGUAGE_OPTIONS.map { it.tag to it.displayName },
                selected = localeTag,
                onSelect = { if (it != localeTag) actions.onLocale(it) },
                modifier = Modifier.semantics { contentDescription = languages },
                availableWidthPx = constraints.maxWidth,
                faces = faces,
            )
        }
        Spacer(Modifier.height(16.dp))
        RowLabel(stringResource(R.string.theme_tooltip))
        Spacer(Modifier.height(10.dp))
        ThemeSwitch(state.themeMode, actions.onTheme, showNames = true)
    }
}

@Composable
private fun WhatsNew(state: SetupState, host: WizardHost, localeTag: String) {
    WizardModel.whatsNewItems(host).forEach { item ->
        SetupCard {
            RowLabel(stringResource(newTitleRes(item)))
            Spacer(Modifier.height(4.dp))
            Hint(phrased(stringResource(newBodyRes(item)), localeTag))
            if (item == WhatsNewItem.FPS) {
                Spacer(Modifier.height(8.dp))
                FrameRateRow(state, phrased(stringResource(R.string.wizard_fps_hint), localeTag))
            }
        }
    }
}

@Composable
private fun SyncPage(env: WizardEnv, wide: Boolean, localeTag: String) {
    val status = env.status()
    SetupCard {
        SyncChip(status, resyncing = false)
        Spacer(Modifier.height(10.dp))
        StatusBody(env.status, Resync.NONE, invalidTime = false)
        if (status.state != SyncState.GREEN) {
            Spacer(Modifier.height(6.dp))
            Hint(phrased(stringResource(R.string.wizard_sync_wait), localeTag), Modifier.padding(horizontal = 4.dp))
        }
    }
    Tiles(env.zone, env.clock, wide)
    Hint(phrased(stringResource(R.string.wizard_sync_zone_hint), localeTag), Modifier.padding(horizontal = 4.dp))
}

@Composable
private fun LookPage(state: SetupState, env: WizardEnv, surface: Int, onSurface: (Int) -> Unit) {
    SetupCard(hasPreview = true) {
        DisplayPreview(state, env.clock, env.fixedNowMs, surface, dragging = false)
        Spacer(Modifier.height(14.dp))
        LookEditor(
            surface = surface,
            onSurface = onSurface,
            lookNow = { state.look(surface) },
            onChange = { next, commit -> state.setLook(surface, next, commit) },
            locked = state.locked,
        )
    }
}

@Composable
private fun RhythmPage(state: SetupState, env: WizardEnv, localeTag: String) {
    val aids = state.rhythm[Rh.CFG_AIDS]
    SetupCard(hasPreview = true) {
        DisplayPreview(state, env.clock, env.fixedNowMs, Customization.SURFACE_OVERLAY, dragging = false)
    }
    SetupCard { WindowSection(state) }
    val accent = AIDS.first { it.bit == Rh.AID_ACCENT }
    SetupCard(contentPadding = PaddingValues(horizontal = CardInset, vertical = 4.dp)) { AidSwitch(accent, aids and accent.bit != 0) { state.setAid(accent.bit, it) } }
    SetupCard {
        RowLabel(stringResource(R.string.wizard_rhythm_others))
        Spacer(Modifier.height(4.dp))
        AIDS.filter { it.bit != Rh.AID_ACCENT }.forEach { aid ->
            AidSwitch(aid, aids and aid.bit != 0) { state.setAid(aid.bit, it) }
        }
    }
    Hint(phrased(stringResource(R.string.wizard_rhythm_more), localeTag), Modifier.padding(horizontal = 4.dp))
}

/** One aid as a plain switch row (the full settings stay on the setup screen's card). */
@Composable
private fun AidSwitch(aid: Aid, on: Boolean, onToggle: (Boolean) -> Unit) {
    SwitchRow(
        label = stringResource(aid.label), hint = stringResource(aid.desc), checked = on, onChange = onToggle,
        leading = { RowIcon(on) { AidGlyph(aid.bit, LocalContentColor.current) } },
    )
}

@Composable
private fun DonePage(state: SetupState, env: WizardEnv, actions: WizardActions, actionsFirst: Boolean) {
    // On phones her full figure and the summary together push Start under the fixed footer.
    if (actionsFirst && !env.overlayActive) LaunchActions(actions)
    DoneSummary(state)
    if (!actionsFirst && !env.overlayActive) LaunchActions(actions)
}

@Composable
private fun DoneSummary(state: SetupState) {
    val rows = listOf(
        stringResource(R.string.battle_start) to (state.battleTime ?: "-"),
        stringResource(R.string.timer_size) to "${Math.round(state.scale)}%",
        stringResource(R.string.frame_rate_label) to stringResource(R.string.frame_rate_value, state.fps),
        stringResource(R.string.look_label) to lookSummary(state.overlayLook, Customization.SURFACE_OVERLAY, state.locked),
        stringResource(R.string.rhythm_title) to rhythmSummary(state.rhythm),
    )
    SetupCard {
        rows.forEachIndexed { i, (k, v) ->
            if (i > 0) RowDivider()
            Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.Top) {
                FieldLabel(k, Modifier.weight(0.45f).padding(top = 2.dp))
                Text(v, style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Bold), modifier = Modifier.weight(0.55f))
            }
        }
    }
}

@Composable
private fun LaunchActions(actions: WizardActions) {
    ActionButton(onClick = actions.onStart, kind = ButtonKind.PRIMARY, modifier = Modifier.fillMaxWidth().testTag(WIZARD_START_TAG)) {
        ButtonIcon(Icons.Filled.PlayArrow)
        Text(stringResource(R.string.start_floating_timer), style = MaterialTheme.typography.labelLarge)
    }
    ActionButton(onClick = actions.onFullscreen, kind = ButtonKind.SECONDARY, modifier = Modifier.fillMaxWidth()) {
        ButtonIcon(Icons.Filled.Fullscreen)
        Text(stringResource(R.string.open_fullscreen_timer), style = MaterialTheme.typography.labelLarge)
    }
}

// ----------------------------------------------------------------- strings

private fun titleRes(step: WizardStep): Int = when (step) {
    WizardStep.WELCOME -> R.string.wizard_welcome_title
    WizardStep.WHATSNEW -> R.string.wizard_new_title
    WizardStep.BATTLE -> R.string.wizard_battle_title
    WizardStep.SYNC -> R.string.wizard_sync_title
    WizardStep.SURFACE -> R.string.wizard_surface_title
    WizardStep.LOOK -> R.string.wizard_look_title
    WizardStep.OFFSETS -> R.string.wizard_offsets_title
    WizardStep.RHYTHM -> R.string.rhythm_title
    WizardStep.DONE -> R.string.wizard_done_title
}

/** A step line's string by its i18n key (explicit: R8's resource shrinker keeps what is named). */
internal fun lineRes(key: String): Int = when (key) {
    "wizard_welcome_line" -> R.string.wizard_welcome_line
    "wizard_welcome_line_plain" -> R.string.wizard_welcome_line_plain
    "wizard_new_line" -> R.string.wizard_new_line
    "wizard_battle_line" -> R.string.wizard_battle_line
    "wizard_sync_line" -> R.string.wizard_sync_line
    "wizard_surface_line" -> R.string.wizard_surface_line
    "wizard_surface_line_web" -> R.string.wizard_surface_line_web
    "wizard_surface_line_native" -> R.string.wizard_surface_line_native
    "wizard_look_line" -> R.string.wizard_look_line
    "wizard_offsets_line" -> R.string.wizard_offsets_line
    "wizard_rhythm_line" -> R.string.wizard_rhythm_line
    "wizard_done_line" -> R.string.wizard_done_line
    "wizard_done_line_upgrade" -> R.string.wizard_done_line_upgrade
    "wizard_done_line_native" -> R.string.wizard_done_line_native
    else -> error("no wizard line $key")
}

private fun newTitleRes(item: WhatsNewItem): Int = when (item) {
    WhatsNewItem.FPS -> R.string.wizard_new_fps_title
    WhatsNewItem.OFFSETS -> R.string.wizard_new_offsets_title
    WhatsNewItem.LOOK -> R.string.wizard_new_look_title
    WhatsNewItem.RHYTHM -> R.string.wizard_new_rhythm_title
    WhatsNewItem.PRACTICE -> R.string.wizard_new_practice_title
}

private fun newBodyRes(item: WhatsNewItem): Int = when (item) {
    WhatsNewItem.FPS -> R.string.wizard_new_fps_body
    WhatsNewItem.OFFSETS -> R.string.wizard_new_offsets_body
    WhatsNewItem.LOOK -> R.string.wizard_new_look_body
    WhatsNewItem.RHYTHM -> R.string.wizard_new_rhythm_body
    WhatsNewItem.PRACTICE -> R.string.wizard_new_practice_body
}

/** How long her first line waits for her figure before it types without her. */
internal const val FIGURE_WAIT_MS = 200L

const val WIZARD_START_TAG = "wizard-start"
