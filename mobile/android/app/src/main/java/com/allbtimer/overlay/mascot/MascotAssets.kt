package com.allbtimer.overlay.mascot

import com.allbtimer.overlay.keyRing
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.indication
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.unit.dp
import com.allbtimer.overlay.ConfigStore
import com.allbtimer.overlay.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/*
 * Her assets and settings: the built figure, manifest, texture and staging
 * table (loaded once per process), the persisted show / voice / intro
 * state, and the header button that shows or hides her.
 */

/** Her built assets, loaded once per process off the main thread. */
class MascotAssets(val figure: Figure, val manifest: MascotManifest, val texture: Bitmap, val staging: Staging?) {
    companion object {
        private val loader = Loader()

        /** True when the APK carries her (assets/mascot at build time). */
        fun available(context: Context): Boolean =
            runCatching { context.assets.list("mascot")?.contains("figure.json") == true }.getOrDefault(false)

        /** Where a stage gets her from. */
        internal var source: suspend (Context) -> MascotAssets? = loader::load

        suspend fun load(context: Context): MascotAssets? = source(context)

        /** Where her manifest alone comes from. */
        internal var manifestSource: (Context) -> MascotManifest? = { context ->
            runCatching { MascotManifest.parse(context.assets.open("mascot/manifest.json").bufferedReader().use { it.readText() }) }.getOrNull()
        }

        /** Her lines without her figure (the battle's calls; what a broken picture must not take along). */
        suspend fun loadManifest(context: Context): MascotManifest? = withContext(Dispatchers.IO) { manifestSource(context) }
    }

    internal class Loader : ComponentCallbacks2 {
        private val loadLock = Mutex()
        private var cached: MascotAssets? = null
        /** Counts the trims, so a decode one of them overtook is not cached after it. */
        private var trims = 0
        private var watching = false

        /**
         * Null when a read failed: nothing of it is kept, and the next stage that needs her (a
         * mount, the page shown again) reads anew. A guide can give way to the corner while the
         * first decode is still running.
         */
        suspend fun load(context: Context): MascotAssets? = loadLock.withLock {
            // Registered once and on the application: no screen is held by the process-wide loader.
            if (!watching) {
                watching = true
                context.applicationContext.registerComponentCallbacks(this)
            }
            val (held, trim) = synchronized(this) { cached to trims }
            held?.let { return@withLock it }
            withContext(Dispatchers.Default) {
                runCatching {
                    val a = context.assets
                    val fig = Figure.load(a.open("mascot/figure.json").bufferedReader().use { it.readText() })
                    val man = MascotManifest.parse(a.open("mascot/manifest.json").bufferedReader().use { it.readText() })
                    val tex = a.open("mascot/figure.webp").use { BitmapFactory.decodeStream(it) } ?: error("figure.webp")
                    // Use `staging.json` when present. A missing file leaves all lines unstaged,
                    // but a read error fails the load so the next attempt can retry.
                    val staging = if ("staging.json" !in a.list("mascot").orEmpty()) null
                    else Staging.parse(a.open("mascot/staging.json").bufferedReader().use { it.readText() })
                    MascotAssets(fig, man, tex, staging)
                }.getOrNull()?.also { keep(it, trim) }
            }
        }

        private fun keep(assets: MascotAssets, trim: Int) = synchronized(this) { if (trim == trims) cached = assets }

        /**
         * No screen of the app is visible: let go of the 4 MB texture while the floating timer
         * runs over a game. A stage still holding it keeps drawing, so it is never recycled here.
         * Only this field is guarded, so the main thread never waits for a decode.
         */
        override fun onTrimMemory(level: Int) {
            if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) synchronized(this) {
                trims++
                cached = null
            }
        }

        override fun onConfigurationChanged(newConfig: Configuration) = Unit

        @Deprecated("Deprecated in Java")
        override fun onLowMemory() = Unit
    }
}

/** Seed the saved toggle before either the guide or the corner requests the figure. */
@Composable
fun mascotFigureWanted(): Boolean {
    val context = LocalContext.current
    if (!remember { MascotAssets.available(context) }) return false
    remember { MascotPrefs.seed(ConfigStore(context)) }
    return MascotPrefsState.shown()
}

/** Her settings (header button, bubble voice toggle, intros given), shared by every composable that shows them. */
object MascotPrefs {
    val shown = MutableStateFlow<Boolean?>(null)
    val voice = MutableStateFlow<Boolean?>(null)
    /** Topics whose intro she has given (persisted by key; null until seeded). */
    var seen: MutableSet<MascotTopic>? = null

    fun seed(store: ConfigStore) {
        if (shown.value == null) shown.value = store.mascotShown
        if (voice.value == null) voice.value = store.mascotVoice
        if (seen == null) {
            val stored = store.mascotSeen
            seen = MascotTopic.entries.filter { it.key in stored }.toMutableSet()
        }
    }
}

/** The header's show / hide button (only in builds that carry her). */
@Composable
fun MascotHeaderButton() {
    val context = LocalContext.current
    if (!remember { MascotAssets.available(context) }) return
    val store = remember { ConfigStore(context) }
    remember { MascotPrefs.seed(store) }
    val shown = MascotPrefsState.shown()
    val label = stringResource(R.string.mascot_show_label)
    val interaction = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    val shape = androidx.compose.foundation.shape.CircleShape
    // As high as the theme switch and the language button, her square icon filling it edge to
    // edge (the circle clips its corners), greyed while she is hidden.
    Box(
        Modifier
            .keyRing(shape)
            .size(MASCOT_BUTTON_DP.dp)
            // A toggle, so a screen reader hears whether she is shown (the desktop's aria-pressed).
            .toggleable(
                value = shown,
                interactionSource = interaction,
                indication = null,
                role = androidx.compose.ui.semantics.Role.Button,
            ) { v ->
                MascotPrefs.shown.value = v
                store.mascotShown = v
            }
            .semantics { contentDescription = label }
            .testTag(MASCOT_BUTTON_TAG),
        contentAlignment = androidx.compose.ui.Alignment.Center,
    ) {
        Box(
            Modifier
                .fillMaxSize()
                .clip(shape)
                .background(androidx.compose.ui.res.colorResource(R.color.ic_launcher_background))
                .indication(interaction, com.allbtimer.overlay.plainRipple()),
        ) {
            // The launcher icon is adaptive (XML, which painterResource cannot draw): its
            // raster foreground holds the square art in its middle 84 of 108 units, scaled so
            // the art meets the button's edges.
            Image(
                painter = androidx.compose.ui.res.painterResource(R.mipmap.ic_launcher_foreground),
                contentDescription = null,
                colorFilter = if (shown) null else GREY,
                modifier = Modifier.fillMaxSize().scale(ICON_ART_SCALE).alpha(if (shown) 1f else 0.5f),
            )
        }
    }
}

/** The header button's size, the height of the controls beside it. */
const val MASCOT_BUTTON_DP = 48
const val MASCOT_BUTTON_TAG = "mascot-button"

/** The adaptive foreground's art spans 84 of its 108 units (ic_launcher_foreground). */
const val ICON_ART_SCALE = 108f / 84f

private val GREY = androidx.compose.ui.graphics.ColorFilter.colorMatrix(
    androidx.compose.ui.graphics.ColorMatrix().apply { setToSaturation(0f) },
)

internal object MascotPrefsState {
    @Composable
    fun shown(): Boolean = MascotPrefs.shown.collectAsState().value ?: true

    @Composable
    fun voice(): Boolean = MascotPrefs.voice.collectAsState().value ?: true
}
