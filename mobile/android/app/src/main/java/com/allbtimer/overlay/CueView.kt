package com.allbtimer.overlay

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Choreographer
import android.view.View
import com.allbtimer.overlay.Customization.Rhythm as R
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToLong

/**
 * Rhythm aids on a live timer surface (docs/core-contracts.md section 13):
 * one custom View laid over the surface box, drawing every cue from the held
 * core plan ([CueTrack]) with its own display list, so a cue frame never
 * re-records the digits. Geometry follows the desktop implementation
 * (`packages/shared/src/surface/TimerSurfaceView.tsx`
 * `applyGeometry` + `surface.css` `.cue-*`): the gutter beside the digits
 * (beat pulse column outermost, bounce dot inside, sharing only the contact
 * instant), the note lane under (or over) the digits, the accent and the
 * brackets around the seconds. Room for the gutter and the lane comes only
 * from the host's padding ([Room]); no aid moves the digits or the offsets.
 *
 * Frames: the core plans once; [scan] says whether a translate / scale or an
 * opacity ramp runs now and when the next step happens. A display-rate frame
 * callback runs only inside those spans (capped to the cue fps on a faster
 * display: every m-th vsync counted from the contact); otherwise one delayed
 * wake at the next step, so Window Accent alone wakes twice a second. No
 * ValueAnimator (an animator scale of 0 would stop it); the animator scale only
 * feeds the reduced-motion env. Draw allocates nothing.
 */
class CueView(context: Context) : View(context) {
    /** Display-clock reads (the calibrated, unsnapped synced clock). */
    interface Clock {
        /** Display ms at a Choreographer frame time (`System.nanoTime` base). */
        fun displayMsAtFrame(frameTimeNanos: Long): Double
        fun displayMsNow(): Double
    }

    /** Frame wakes driven by Choreographer or advanced manually. */
    interface Scheduler {
        fun frame(view: CueView)
        fun delayed(view: CueView, delayMs: Long)
        fun cancel(view: CueView)
    }

    object SharedClock : Clock {
        override fun displayMsAtFrame(frameTimeNanos: Long): Double {
            // Choreographer stamps on CLOCK_MONOTONIC, the clock reads
            // CLOCK_BOOTTIME: their gap grows across a suspend, so take it
            // per frame.
            val boot = frameTimeNanos + (SystemClock.elapsedRealtimeNanos() - System.nanoTime())
            return SharedRemoteClock.authoritativeUtcNsAt(boot) / 1e6 + SharedRemoteClock.currentCalibrationMs()
        }

        override fun displayMsNow(): Double =
            SharedRemoteClock.authoritativeUtcNs() / 1e6 + SharedRemoteClock.currentCalibrationMs()
    }

    object ChoreographerScheduler : Scheduler {
        override fun frame(view: CueView) {
            Choreographer.getInstance().removeFrameCallback(view.frameCallback)
            Choreographer.getInstance().postFrameCallback(view.frameCallback)
        }

        override fun delayed(view: CueView, delayMs: Long) {
            Choreographer.getInstance().removeFrameCallback(view.frameCallback)
            Choreographer.getInstance().postFrameCallbackDelayed(view.frameCallback, delayMs)
        }

        override fun cancel(view: CueView) {
            Choreographer.getInstance().removeFrameCallback(view.frameCallback)
        }
    }

    /**
     * Room the drawn aids take from the host's padding, in px of the digit
     * size [fs] (the desktop gutter and lane formulas): [left] for the gutter,
     * [bottom] / [top] for the note lane. What an aid draws further out is
     * whole too: [reachOut] says how far past the digits and offsets.
     */
    class Room {
        var left = 0
        var top = 0
        var bottom = 0

        internal var gwP = 0f
        internal var gwB = 0f
        internal var colGap = 0f
        internal var gutW = 0f
        internal var gutGap = 0f
        internal var laneH = 0f
        internal var dot = 0f
        internal var lw = 0f
        internal var pr = 0f
        internal var ringR = 0f
        internal var ringT = 0f
        internal var floorY = 0f
        internal var pipCy = 0f

        /** Half the approach circle at its start size, and the brackets' outer end at the start of their way in. */
        private var reach = 0f
        private var way = 0f
        private var wayShort = 0f
        internal var outL = 0
        internal var outT = 0
        internal var outR = 0
        internal var outB = 0

        /** The brackets' reach past the content's ends as it is with centiseconds (negative: inside). */
        internal var farL = 0f
        internal var farR = 0f

        /**
         * The least margin on each side that keeps the approach circle and the brackets whole, for a
         * content box (digits and offsets) [w] x [h] px with the digits' ink from [rowTop] and the
         * seconds from [ssL] to [ssR]; [centis]: a pair follows them. Contracts 13.3, the desktop's `--room-*`.
         */
        fun reachOut(w: Float, h: Float, rowTop: Float, ssL: Float, ssR: Float, centis: Boolean) {
            val cy = rowTop + pipCy
            outT = ceil(max(0f, reach - cy)).toInt()
            outB = ceil(max(0f, reach - (h - cy))).toInt()
            val near = if (centis) way else wayShort
            outL = ceil(max(0f, near - ssL)).toInt()
            outR = ceil(max(0f, near - (w - ssR))).toInt()
            farL = way - ssL
            farR = way - (w - ssR)
        }

        /** [asc] = digit ink above the baseline (px), [slot] = one digit's advance (px). */
        fun compute(config: IntArray, drawn: Int, fs: Float, asc: Float, slot: Float, density: Float) {
            val bounce = drawn and R.AID_BOUNCE != 0
            val pulse = drawn and R.AID_PULSE != 0
            val ring = pulse && drawn and R.DRAWN_RING != 0
            val highway = drawn and R.AID_HIGHWAY != 0
            val rowH = asc * 1.6f
            lw = max(1.2f * density, rowH * 0.022f)
            val kb = config[R.CFG_BOUNCE_SIZE] / 100f
            val kp = config[R.CFG_PULSE_SIZE] / 100f
            dot = 0.18f * rowH * kb
            pr = 0.095f * rowH * kp
            // A least line width belongs to 100 %, so every step of a slider shows.
            ringT = max(1f * density, fs * 0.035f) * (config[R.CFG_RING_WIDTH] / 100f)
            ringR = pr * 1.3f + ringT / 2f
            gwB = if (bounce) max(max(0.55f * slot, dot * 1.9f), 0.5f * rowH * kb + 4f * density) else 0f
            gwP = if (pulse) max(0.55f * slot, 2f * pr * 1.5f + 4f * density) else 0f
            val ringD = (2f * ringR + ringT) * (config[R.CFG_RING_START] / 100f)
            if (ring) gwP = max(gwP, if (bounce) ringD else ringD - fs * 0.2f)
            reach = if (ring) ringD / 2f else 0f
            val brackets = drawn and R.AID_BRACKETS != 0
            val near = 0.06f + 0.2f * config[R.CFG_BRACKETS_SIZE] / 100f
            way = if (brackets) fs * (near + bracketTravelEm(config, true)) else 0f
            wayShort = if (brackets) fs * (near + bracketTravelEm(config, false)) else 0f
            colGap = if (bounce && pulse) fs * 0.1f else 0f
            gutW = gwP + colGap + gwB
            gutGap = max(2f * density, fs * 0.12f)
            floorY = asc + max(1f * density, rowH * 0.01f)
            pipCy = asc / 2f
            left = if (bounce || pulse) ceil(gutW + gutGap).toInt() else 0
            val k = config[R.CFG_HIGHWAY_SIZE] / 100f
            laneH = fs * 0.34f * k
            val lane = if (highway) ceil(laneH + 0.14f * fs).toInt() else 0
            val above = config[R.CFG_HIGHWAY_LANE] == 1
            top = if (above) lane else 0
            bottom = if (above) 0 else lane
        }
    }

    var clock: Clock = SharedClock
    var scheduler: Scheduler = ChoreographerScheduler

    internal val frameCallback = Choreographer.FrameCallback { nanos -> onFrame(clock.displayMsAtFrame(nanos)) }

    private val track = CueTrack()
    private val config = R.DEFAULT
    private var drawn = 0
    private var reduced = false
    private var battleStartMs = Long.MIN_VALUE
    private var hasBattle = false
    private var practice: PracticeBattle? = null
    /** The host's frames run ([setLive]). */
    internal var live = false
        private set
    /** Display ms of the still picture, NaN while the aids move ([rest], [move]). */
    private var stillMs = Double.NaN
    private var windowShown = false
    private var attached = false
    private var accentLabel: TimerLabelView? = null

    /** The room for the current config (hosts read it after [setConfig]). */
    val room = Room()

    /** Override `invalidate()` to isolate drawing costs from framework allocations. */
    internal var invalidateHook: Runnable? = null

    /** Frames drawn and wakes taken. */
    var framesDrawn = 0L
        private set
    var wakes = 0L
        private set
    var plans = 0L
        private set

    // ------------------------------------------------------------ anchors
    private var fs = 0f
    private var asc = 0f
    private var rowL = 0f
    private var rowT = 0f
    private var rowR = 0f
    private var rowB = 0f
    private var ssL = 0f
    private var ssR = 0f
    private var laneEdge = 0f
    private var gutL = 0f
    private var seeThrough = false
    private var groundOpaque = 0xFF000000.toInt()
    private var anchored = false

    // ------------------------------------------------------------ instances
    private val segInst = IntArray(R.PLAN_CAPACITY * R.MAX_COPIES)
    private val instEl = IntArray(MAX_INST)
    private val instKey = IntArray(MAX_INST)
    private val instOp = FloatArray(MAX_INST)
    private val instTx = FloatArray(MAX_INST)
    private val instTy = FloatArray(MAX_INST)
    private val instSc = FloatArray(MAX_INST)
    private val prevOp = FloatArray(MAX_INST)
    private val prevTx = FloatArray(MAX_INST)
    private val prevTy = FloatArray(MAX_INST)
    private val prevSc = FloatArray(MAX_INST)
    private var instCount = 0
    private var idle = true
    private var prevIdle = true

    // ------------------------------------------------------------ cap grid
    private var lastDrawnMotionT = Double.NaN
    private var displayHz = 60f
    internal val capForTest get() = capM
    private var capM = 1
    private var periodMs = 1000.0 / 60.0
    private var centreMs = 0
    private var windowMs = 0

    // ------------------------------------------------------------ paints
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val fade = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val rect = RectF()
    private val shapePath = Path()
    private var centis = true
    private val bracketL = Path()
    private val bracketR = Path()
    private var shapeStroke = 0f
    /** One dp of the lane's lines, at the highway's size. */
    private var laneLine = 0f
    private var noteW = 0f
    private var noteH = 0f
    private var barX = 0f
    private var travel = 0f
    private var dir = 1f
    private var zoneW = 0f

    init {
        isClickable = false
        isFocusable = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setWillNotDraw(false)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // The host lays it over its box: it takes no room in a wrapping layout
        // pass, and fills an exact (MATCH_PARENT) one.
        fun size(spec: Int) = if (MeasureSpec.getMode(spec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(spec) else 0
        setMeasuredDimension(size(widthMeasureSpec), size(heightMeasureSpec))
    }

    /** Called when the drawn aids (and so [room]) change outside [setConfig] (reduced motion). */
    var onRoomChanged: (() -> Unit)? = null

    // ------------------------------------------------------------ host API

    /**
     * The packed config and the label whose seconds the "digits" accent
     * tints. Configuration only (copies [packed]); fills [room] for the
     * host's padding from [label]'s current size.
     */
    fun setConfig(packed: IntArray, label: TimerLabelView) {
        val next = R.sanitize(packed)
        val changed = !next.contentEquals(config)
        System.arraycopy(next, 0, config, 0, R.CONFIG_LEN)
        setDisplayRate(displayHz)
        if (accentLabel !== label) {
            accentLabel?.setSecondsAccent(0)
            accentLabel = label
        }
        val window = R.windowGeometry(config[R.CFG_WINDOW_START_CS], config[R.CFG_WINDOW_END_CS])
        centreMs = window.centreMs
        windowMs = window.widthMs
        readEnv()
        measureRoom(label)
        if (changed) {
            // An edit that keeps the digit box (side, shape, window, sizes) never
            // reaches setAnchors: rebuild the geometry from the new config here.
            if (anchored) {
                buildGeometry()
                invalidate()
            }
            restart()
        }
    }

    /** Aid bits drawn now (core `drawn_aids`, `DRAWN_RING` included). */
    val drawnAids: Int get() = drawn

    // The preview transforms the entire 100% drawing. Live HUDs lay out at the
    // chosen size, so every dp (including stroke minima and gaps) scales with it.
    internal var overlayScale = 1f
    private val cueDensity get() = resources.displayMetrics.density * overlayScale

    /** Recompute [room] for [label]'s current text size (scale / face changes). */
    fun measureRoom(label: TimerLabelView) {
        measureRoom(label.paint, label.inkTopPx, room)
    }

    /** [out] = the room for digits drawn with [paint] ([inkTop] = their ink above the baseline, px). */
    fun measureRoom(paint: Paint, inkTop: Float, out: Room) {
        out.compute(config, drawn, paint.textSize, inkTop, paint.measureText("00") / 2f, cueDensity)
    }

    fun setBattleStart(startMs: Long) {
        if (hasBattle && startMs == battleStartMs) return
        battleStartMs = startMs
        hasBattle = true
        restart()
    }

    /** Practice supplies its rolling battle and follows motion changes even with no aids. */
    internal fun setPractice(battle: PracticeBattle, reducedMotion: Boolean) {
        practice = battle
        reduced = reducedMotion
        hasBattle = true
        readEnv()
        restart()
    }

    /** Cues run only while the surface is live (the host's own frames run). */
    fun setLive(value: Boolean) {
        if (value == live) return
        live = value
        restart()
    }

    /** One still picture, of display instant [ms], and no wake until the next one or [move]. */
    fun rest(ms: Double = clock.displayMsNow()) {
        if (ms == stillMs) return
        stillMs = ms
        scheduler.cancel(this)
        if (running()) tickNow()
    }

    /** The aids follow their clock again after [rest]. */
    fun move() {
        if (stillMs.isNaN()) return
        stillMs = Double.NaN
        if (running()) tickNow()
    }

    /** The middle of the user's window in the second the digits show at [nowMs]: every aid is seen there. */
    fun windowMiddleMs(nowMs: Long): Double {
        val end = battleStartMs + BATTLE_MS
        val second = Math.floorDiv(end - nowMs + 5, 1000L) * 1000L
        return (end - second - centreMs).coerceAtMost(end - 1).toDouble()
    }

    /** The clock was re-anchored (a sync round, a calibration edit): re-time the pending wake. */
    fun reanchor() {
        if (running()) tickNow()
    }

    /**
     * Where the digits are, in this view's coordinates (the host's box):
     * the ink row, the seconds pair's x range, the lane's outer edge (bottom
     * edge of a lane below, top edge of a lane above), the gutter's left edge
     * (the box's own padding edge: side offset columns sit between the gutter
     * and the digits). Layout passes only.
     */
    fun setAnchors(
        fontPx: Float, ascentPx: Float,
        rowLeft: Float, rowTop: Float, rowRight: Float, rowBottom: Float,
        secondsLeft: Float, secondsRight: Float, laneEdgePx: Float,
        seeThroughGround: Boolean, groundOpaqueArgb: Int,
        gutterLeftPx: Float, hasCentis: Boolean,
    ) {
        if (anchored && hasCentis == centis && gutterLeftPx == gutL && fontPx == fs && ascentPx == asc && rowLeft == rowL && rowTop == rowT && rowRight == rowR &&
            rowBottom == rowB && secondsLeft == ssL && secondsRight == ssR && laneEdgePx == laneEdge &&
            seeThroughGround == seeThrough && groundOpaqueArgb == groundOpaque
        ) {
            return
        }
        gutL = gutterLeftPx
        centis = hasCentis
        fs = fontPx
        asc = ascentPx
        rowL = rowLeft
        rowT = rowTop
        rowR = rowRight
        rowB = rowBottom
        ssL = secondsLeft
        ssR = secondsRight
        laneEdge = laneEdgePx
        seeThrough = seeThroughGround
        groundOpaque = groundOpaqueArgb
        anchored = true
        buildGeometry()
        invalidate()
    }

    // ------------------------------------------------------------ lifecycle

    private val displayWatch = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            val current = display ?: return
            if (attached && displayId == current.displayId) setDisplayRate(current.refreshRate)
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        attached = true
        context.getSystemService(DisplayManager::class.java)
            .registerDisplayListener(displayWatch, Handler(Looper.getMainLooper()))
        setDisplayRate(display?.refreshRate ?: 60f)
        if (Build.VERSION.SDK_INT >= 33) {
            ValueAnimator.registerDurationScaleChangeListener(scaleListener as ValueAnimator.DurationScaleChangeListener)
        }
        readEnv()
        restart()
    }

    override fun onDetachedFromWindow() {
        if (Build.VERSION.SDK_INT >= 33) {
            ValueAnimator.unregisterDurationScaleChangeListener(scaleListener as ValueAnimator.DurationScaleChangeListener)
        }
        attached = false
        context.getSystemService(DisplayManager::class.java).unregisterDisplayListener(displayWatch)
        scheduler.cancel(this)
        accentLabel?.setSecondsAccent(0)
        super.onDetachedFromWindow()
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        val shown = visibility == VISIBLE
        if (shown == windowShown) return
        windowShown = shown
        restart()
    }

    private val scaleListener: Any? = if (Build.VERSION.SDK_INT >= 33) {
        ValueAnimator.DurationScaleChangeListener {
            post {
                // The practice host follows both the system and its own switch for the entire scene.
                if (practice == null) {
                    readEnv()
                    restart()
                }
            }
        }
    } else {
        null
    }

    private fun readEnv() {
        if (practice == null) reduced = !ValueAnimator.areAnimatorsEnabled()
        val nextDrawn = R.drawnAids(config, env())
        if (nextDrawn != drawn) {
            drawn = nextDrawn
            accentLabel?.let { measureRoom(it) }
            onRoomChanged?.invoke()
        }
    }

    private fun env(): Int = if (reduced) R.ENV_REDUCED_MOTION else 0

    private fun running(): Boolean = live && windowShown && hasBattle && drawn != 0 && attached

    private fun restart() {
        track.clear()
        if (!running()) {
            scheduler.cancel(this)
            if (!idle || instCount != 0) {
                instCount = 0
                idle = true
                accentLabel?.setSecondsAccent(0)
                invalidate()
            }
            return
        }
        tickNow()
    }

    private fun tickNow() = onFrame(if (stillMs.isNaN()) clock.displayMsNow() else stillMs)

    /** Display refresh rate (Hz) for the cue fps cap. */
    internal fun setDisplayRate(hz: Float) {
        if (!hz.isFinite() || hz <= 0f) return
        displayHz = hz
        periodMs = 1000.0 / hz
        capM = capDivisor(hz, config[R.CFG_CUE_FPS])
    }

    // ------------------------------------------------------------ frames

    internal fun onFrame(t: Double) {
        if (!running()) return
        wakes++
        // At 10 fps the digits may still show the old battle throughout a
        // narrow first window. Resolve the new one on the cue clock itself.
        val battle = practice
        if (track.stale(t) || (battle != null && t >= battleStartMs + BATTLE_MS)) {
            val at = floor(t).toLong()
            if (battle != null) battleStartMs = battle.battleStartMs(at)
            track.replan(at, battleStartMs, config, env())
            plans++
            groupInstances()
        }
        val next = track.scan(t)
        val moving = track.motionNow
        val ramp = moving || track.fadeNow
        var motionT = t
        if (moving && capM > 1) {
            // Every-second contacts sit at battle end - centre - 1000 j.
            val phase = floorMod((battleStartMs + BATTLE_MS - centreMs).toDouble(), 1000.0)
            val a = t - floorMod(t - phase, 1000.0)
            val n = Math.round((t - a) / periodMs)
            val g = n - Math.floorMod(n, capM.toLong())
            motionT = a + g * periodMs
        }
        sample(t, motionT)
        // A dropped grid vsync still owes its sample. Step flashes use the
        // real display instant even while positions hold the previous sample.
        if ((motionT != lastDrawnMotionT || stepChanged()) && changed()) {
            lastDrawnMotionT = motionT
            framesDrawn++
            applyAccentDigits()
            val hook = invalidateHook
            if (hook != null) hook.run() else invalidate()
        }
        if (!stillMs.isNaN()) return
        if (ramp) {
            scheduler.frame(this)
        } else {
            var wake = if (battle == null) next else minOf(next, (battleStartMs + BATTLE_MS).toDouble())
            val until = track.validUntilMs()
            if (until != Long.MAX_VALUE && until < wake) wake = until.toDouble()
            if (wake.isInfinite()) {
                scheduler.cancel(this)
            } else {
                scheduler.delayed(this, ceil(max(0.0, wake - t)).toLong())
            }
        }
    }

    /** Groups the held plan's segments into drawn instances (desktop keys). */
    private fun groupInstances() {
        instCount = 0
        val n = track.count
        for (i in 0 until n) {
            val el = track.element(i)
            for (k in 0 until R.MAX_COPIES) {
                if (k >= track.copies(i)) {
                    segInst[i * R.MAX_COPIES + k] = -1
                    continue
                }
                var found = -1
                for (j in 0 until instCount) {
                    if (instEl[j] == el && instKey[j] == k) {
                        found = j
                        break
                    }
                }
                if (found < 0 && instCount < MAX_INST) {
                    found = instCount++
                    instEl[found] = el
                    instKey[found] = k
                }
                segInst[i * R.MAX_COPIES + k] = found
            }
        }
        lastDrawnMotionT = Double.NaN
        prevOp.fill(-1f)
    }

    private fun sample(t: Double, motionT: Double) {
        for (j in 0 until instCount) {
            instOp[j] = Float.NaN
            instTx[j] = Float.NaN
            instTy[j] = Float.NaN
            instSc[j] = Float.NaN
        }
        idle = track.count == 0
        val n = track.count
        for (i in 0 until n) {
            val prop = track.prop(i)
            for (k in 0 until track.copies(i)) {
                val j = segInst[i * R.MAX_COPIES + k]
                if (j < 0) continue
                var v = track.value(i, k, if (prop == R.PROP_OPACITY) t else motionT)
                if (v.isNaN() && prop != R.PROP_OPACITY) v = track.value(i, k, t)
                if (v.isNaN()) continue
                when (prop) {
                    R.PROP_OPACITY -> instOp[j] = v
                    R.PROP_TX -> instTx[j] = v
                    R.PROP_TY -> instTy[j] = v
                    R.PROP_SCALE -> instSc[j] = v
                }
            }
        }
    }

    private fun stepChanged(): Boolean {
        for (j in 0 until instCount) {
            when (instEl[j]) {
                R.EL_ACCENT, R.EL_READY, R.EL_BRACKET_FLASH, R.EL_FLOOR_FLASH ->
                    if (!same(instOp[j], prevOp[j])) return true
            }
        }
        return false
    }

    private fun changed(): Boolean {
        var diff = idle != prevIdle
        prevIdle = idle
        for (j in 0 until instCount) {
            if (!same(instOp[j], prevOp[j]) || !same(instTx[j], prevTx[j]) || !same(instTy[j], prevTy[j]) ||
                !same(instSc[j], prevSc[j])
            ) {
                diff = true
            }
            prevOp[j] = instOp[j]
            prevTx[j] = instTx[j]
            prevTy[j] = instTy[j]
            prevSc[j] = instSc[j]
        }
        return diff
    }

    private fun same(a: Float, b: Float): Boolean = (a.isNaN() && b.isNaN()) || abs(a - b) < 0.05f

    /** Window Accent "digits": the label tints its own seconds pair. */
    private fun applyAccentDigits() {
        val label = accentLabel ?: return
        if (drawn and R.AID_ACCENT == 0 || config[R.CFG_ACCENT_STYLE] != R.ACCENT_DIGITS) {
            label.setSecondsAccent(0)
            return
        }
        var best = 0f
        for (j in 0 until instCount) {
            if (instEl[j] == R.EL_ACCENT) best = max(best, level(instOp[j]))
        }
        val a = best * pct(R.CFG_ACCENT_OPACITY)
        label.setSecondsAccent(if (a <= 0f) 0 else argb(config[R.CFG_ACCENT_RGB], a))
    }

    // ------------------------------------------------------------ geometry

    // Compose previews and screen-fit HUDs scale the display list after drawing.
    // Snap in final device pixels, then map back to this view's coordinates.
    private var projection = 1f
    private var originX = 0f
    private var originY = 0f
    private var previewZoom = 1f
    private val judgement = RectF()
    private val targetBounds = RectF()
    private var target: Bitmap? = null
    private var targetKey: TargetKey? = null

    internal fun projectLane(scale: Float, x: Float = 0f, y: Float = 0f, zoom: Float = 1f) {
        if (scale <= 0f || (scale == projection && x == originX && y == originY && zoom == previewZoom)) return
        projection = scale
        originX = x
        originY = y
        previewZoom = zoom
        if (anchored && drawn and R.AID_HIGHWAY != 0) {
            alignLane()
            invalidate()
        }
    }

    private fun alignLane() {
        val s = projection
        val lane = room.laneH * s
        val unit = resources.displayMetrics.density * s / previewZoom
        val k = config[R.CFG_HIGHWAY_SIZE] / 100f
        val line = max(1, Math.round(minOf(3 * unit * k, lane * 0.12f)))
        val height = max(1, Math.round(lane))
        fun snap(p: Float, span: Int) = Math.round(p - span / 2f) + span / 2f
        val right = dir < 0f
        val edge = originX + s * (if (right) rowR else rowL)
        val limit = (rowR - rowL) * s / 4
        val inset = minOf(limit, max(10 * cueDensity * s, lane * 0.9f))
        var x = snap(edge + dir * inset, line)
        // The core budgets at most one third of the approach beyond the bar.
        if (abs(x - edge) > limit) x -= dir
        val y = snap(originY + laneEdge * s + (if (room.top > 0) lane else -lane) / 2, height)
        barX = (x - originX) / s
        val mid = (y - originY) / s
        travel = if (right) barX - rowL else rowR - barX
        zoneW = travel / max(1, config[R.CFG_HIGHWAY_APPROACH_MS]) * windowMs
        judgement.set(barX - line / (2 * s), mid - height / (2 * s), barX + line / (2 * s), mid + height / (2 * s))

        // Round the overhang, never the whole shape: both edges have the line's parity.
        val shape = config[R.CFG_HIGHWAY_SHAPE]
        val diamond = if (shape == R.SHAPE_DIAMOND) 0.78f * 1.4142136f else 1f
        val pointed = shape == R.SHAPE_STAR || shape == R.SHAPE_DIAMOND
        val minimum = if (pointed) max(4f, 3 * unit) else 0f
        val extra = max(1, ceil((minimum - line) / 2).toInt())
        val w = line + 2 * max(extra, Math.round((noteW * s * diamond - line) / 2))
        val h = max(if (height % 2 == 0) 2 else 1, height + 2 * Math.round((noteH * s * diamond - height) / 2))
        targetBounds.set(barX - w / (2 * s), mid - h / (2 * s), barX + w / (2 * s), mid + h / (2 * s))
        val key = TargetKey(
            shape, right, w, h, if (shape == R.SHAPE_BAR || shape == R.SHAPE_RING) unit else 0f,
            k, argb(config[R.CFG_HIGHWAY_RGB], pct(R.CFG_HIGHWAY_OPACITY) * 0.35f),
        )
        if (key != targetKey) {
            targetKey = key
            target = paintTarget(key)
        }
    }

    private data class TargetKey(val shape: Int, val right: Boolean, val w: Int, val h: Int, val unit: Float, val k: Float, val color: Int)

    /** Rasterize just the fixed target when its geometry changes. Mirroring its
     * coverage avoids different antialiasing weights on opposite curved edges. */
    private fun paintTarget(key: TargetKey): Bitmap {
        val (shape, _, w, h, unit, k, color) = key
        val image = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(image)
        fill.color = color
        rect.set(0f, 0f, w.toFloat(), h.toFloat())
        when (shape) {
            R.SHAPE_CAPSULE -> c.drawRoundRect(rect, w / 2f, w / 2f, fill)
            R.SHAPE_BAR -> c.drawRoundRect(rect, unit, unit, fill)
            R.SHAPE_RING, R.SHAPE_DISC -> {
                val ring = Path()
                ring.addOval(rect, Path.Direction.CW)
                val thickness = max(1.5f * unit * k, w * 0.16f)
                if (shape == R.SHAPE_RING && thickness * 2 < minOf(w, h)) {
                    rect.inset(thickness, thickness)
                    ring.addOval(rect, Path.Direction.CCW)
                }
                c.drawPath(ring, fill)
            }
            else -> {
                val bounds = RectF()
                shapePath.computeBounds(bounds, true)
                c.scale(w / bounds.width(), h / bounds.height())
                c.translate(-bounds.left, -bounds.top)
                c.drawPath(shapePath, fill)
            }
        }
        if (shape != R.SHAPE_CHEVRON) {
            val pixels = IntArray(w * h)
            image.getPixels(pixels, 0, w, 0, 0, w, h)
            for (row in 0 until h) for (i in 0 until w / 2) pixels[row * w + w - 1 - i] = pixels[row * w + i]
            image.setPixels(pixels, 0, w, 0, 0, w, h)
        }
        return image
    }

    private fun buildGeometry() {
        val density = cueDensity
        val rowW = rowR - rowL
        // The size scales the whole lane alike: its height, the bar, the notes, every line.
        val k = config[R.CFG_HIGHWAY_SIZE] / 100f
        laneLine = density * k
        val laneH = room.laneH
        val barRight = config[R.CFG_HIGHWAY_SIDE] == 1
        dir = if (barRight) -1f else 1f
        val b = laneH * 0.78f
        val shape = config[R.CFG_HIGHWAY_SHAPE]
        when (shape) {
            R.SHAPE_BAR -> { noteW = max(3f * laneLine, b * 0.26f); noteH = b * 1.1f }
            R.SHAPE_CAPSULE -> { noteW = b * 0.5f; noteH = b * 1.1f }
            R.SHAPE_CHEVRON -> { noteW = b * 0.75f; noteH = b }
            else -> { noteW = b; noteH = b }
        }
        buildShape(shape, barRight, density)
        if (drawn and R.AID_HIGHWAY != 0) alignLane()
        // Brackets: "[" and "]" in their own box, the open side away from the seconds.
        val bw = 0.2f * fs * config[R.CFG_BRACKETS_SIZE] / 100f
        val bh = (rowB - rowT) * 0.92f
        val bt = 0.055f * fs
        bracketL.rewind()
        bracketL.moveTo(bw, bt / 2f)
        bracketL.lineTo(bt / 2f, bt / 2f)
        bracketL.lineTo(bt / 2f, bh - bt / 2f)
        bracketL.lineTo(bw, bh - bt / 2f)
        bracketR.rewind()
        bracketR.moveTo(0f, bt / 2f)
        bracketR.lineTo(bw - bt / 2f, bt / 2f)
        bracketR.lineTo(bw - bt / 2f, bh - bt / 2f)
        bracketR.lineTo(0f, bh - bt / 2f)
        // The far end of the lane fades into the ground (opaque grounds only).
        val laneW = rowW * 0.14f
        val clear = groundOpaque and 0x00FFFFFF
        fade.shader = if (barRight) {
            LinearGradient(rowL + laneW, 0f, rowL, 0f, clear, groundOpaque, Shader.TileMode.CLAMP)
        } else {
            LinearGradient(rowR - laneW, 0f, rowR, 0f, clear, groundOpaque, Shader.TileMode.CLAMP)
        }
    }

    /** One note shape centred on (0, 0), [noteW] x [noteH] (`surface.css` shapes). */
    private fun buildShape(shape: Int, barRight: Boolean, density: Float) {
        val p = shapePath
        p.rewind()
        val hw = noteW / 2f
        val hh = noteH / 2f
        shapeStroke = 0f
        when (shape) {
            R.SHAPE_CAPSULE -> { rect.set(-hw, -hh, hw, hh); p.addRoundRect(rect, hw, hw, Path.Direction.CW) }
            R.SHAPE_BAR -> { rect.set(-hw, -hh, hw, hh); p.addRoundRect(rect, density, density, Path.Direction.CW) }
            R.SHAPE_DISC -> { rect.set(-hw, -hh, hw, hh); p.addOval(rect, Path.Direction.CW) }
            R.SHAPE_RING -> {
                shapeStroke = max(1.5f * laneLine, noteW * 0.16f)
                val s = shapeStroke / 2f
                rect.set(-hw + s, -hh + s, hw - s, hh - s)
                p.addOval(rect, Path.Direction.CW)
            }
            R.SHAPE_DIAMOND -> {
                val d = noteW * 0.78f * 0.7071f
                p.moveTo(0f, -d); p.lineTo(d, 0f); p.lineTo(0f, d); p.lineTo(-d, 0f); p.close()
            }
            R.SHAPE_CHEVRON -> {
                val pts = if (barRight) CHEVRON_RIGHT else CHEVRON_LEFT
                polygon(p, pts)
            }
            R.SHAPE_STAR -> polygon(p, STAR)
        }
    }

    private fun polygon(p: Path, pts: FloatArray) {
        var i = 0
        while (i < pts.size) {
            val x = -noteW / 2f + pts[i] * noteW
            val y = -noteH / 2f + pts[i + 1] * noteH
            if (i == 0) p.moveTo(x, y) else p.lineTo(x, y)
            i += 2
        }
        p.close()
    }

    // ------------------------------------------------------------ draw

    override fun onDraw(canvas: Canvas) {
        if (!anchored || drawn == 0 || !running()) return
        drawFrame(canvas)
    }

    /** One cue frame from the sampled values (no clock read, no allocation). */
    internal fun drawFrame(canvas: Canvas) {
        var accentLevel = 0f
        var readyLevel = 0f
        for (j in 0 until instCount) {
            when (instEl[j]) {
                R.EL_ACCENT -> accentLevel = max(accentLevel, level(instOp[j]))
                R.EL_READY -> readyLevel = max(readyLevel, level(instOp[j]))
            }
        }
        if (drawn and (R.AID_PULSE or R.AID_BOUNCE) != 0) drawGutter(canvas, accentLevel, readyLevel)
        if (drawn and R.AID_HIGHWAY != 0) drawLane(canvas, accentLevel)
        if (drawn and R.AID_ACCENT != 0) drawAccent(canvas)
        if (drawn and R.AID_BRACKETS != 0) drawBrackets(canvas)
    }

    private fun drawGutter(canvas: Canvas, accentLevel: Float, readyLevel: Float) {
        val density = cueDensity
        val pulse = drawn and R.AID_PULSE != 0
        val bounce = drawn and R.AID_BOUNCE != 0
        if (pulse) {
            val cx = gutL + room.gwP / 2f
            val cy = rowT + room.pipCy
            for (j in 0 until instCount) {
                val el = instEl[j]
                if (el == R.EL_PIP) {
                    val a = level(instOp[j]) * pct(R.CFG_PULSE_OPACITY)
                    if (a <= 0f) continue
                    val s = scaleOf(instSc[j])
                    val r = room.pr * s
                    fill.color = argb(config[R.CFG_PULSE_RGB], a)
                    canvas.drawCircle(cx, cy, r, fill)
                    if (readyLevel > 0f) ringAt(canvas, cx, cy, r + 3f * density * s, 1.5f * density * s, a * readyLevel, config[R.CFG_ACCENT_RGB])
                } else if (el == R.EL_RING) {
                    val a = level(instOp[j]) * pct(R.CFG_RING_OPACITY)
                    if (a <= 0f) continue
                    val s = scaleOf(instSc[j])
                    ringAt(canvas, cx, cy, room.ringR * s, room.ringT * s, a, config[R.CFG_RING_RGB])
                }
            }
        }
        if (bounce) {
            val colL = gutL + room.gwP + room.colGap
            val colR = colL + room.gwB
            val cx = (colL + colR) / 2f
            val floorY = rowT + room.floorY
            val inset = room.gwB * 0.08f
            val lw = room.lw
            val boOp = pct(R.CFG_BOUNCE_OPACITY)
            if (!idle) {
                rect.set(colL + inset, floorY - lw / 2f, colR - inset, floorY + lw / 2f)
                fill.color = argb(config[R.CFG_BOUNCE_RGB], boOp * 0.55f)
                canvas.drawRoundRect(rect, lw, lw, fill)
            }
            if (accentLevel > 0f) {
                rect.set(colL + inset, floorY - lw / 2f, colR - inset, floorY + lw / 2f)
                fill.color = argb(config[R.CFG_ACCENT_RGB], boOp * 0.55f * accentLevel)
                canvas.drawRoundRect(rect, lw, lw, fill)
            }
            for (j in 0 until instCount) {
                val rgb = config[R.CFG_BOUNCE_RGB]
                when (instEl[j]) {
                    R.EL_FLOOR_FLASH -> {
                        val a = level(instOp[j]) * boOp
                        if (a <= 0f) continue
                        rect.set(colL + inset, floorY - lw * 1.1f, colR - inset, floorY + lw * 1.1f)
                        fill.color = argb(rgb, a)
                        canvas.drawRoundRect(rect, lw, lw, fill)
                    }
                    R.EL_DOT -> {
                        val a = level(instOp[j]) * boOp
                        if (a <= 0f) continue
                        val ty = if (instTy[j].isNaN()) 0f else instTy[j]
                        val r = room.dot / 2f
                        val cy = floorY - lw / 2f - r - 2f * room.dot * ty / 1000f
                        fill.color = argb(rgb, a)
                        canvas.drawCircle(cx, cy, r, fill)
                        if (accentLevel > 0f) glowCircle(canvas, cx, cy, r, a * accentLevel, room.dot * 0.8f)
                        if (readyLevel > 0f) ringAt(canvas, cx, cy, r + 3f * density, 1.5f * density, a * readyLevel, config[R.CFG_ACCENT_RGB])
                    }
                }
            }
        }
    }

    private fun drawLane(canvas: Canvas, accentLevel: Float) {
        val density = cueDensity
        val laneH = room.laneH
        val above = config[R.CFG_HIGHWAY_LANE] == 1
        val top = if (above) laneEdge else laneEdge - laneH
        val mid = judgement.centerY()
        val hwOp = pct(R.CFG_HIGHWAY_OPACITY)
        val hw = config[R.CFG_HIGHWAY_RGB]
        if (!idle) {
            fill.color = argb(hw, hwOp * 0.35f)
            canvas.drawRect(rowL, mid - laneLine, rowR, mid + laneLine, fill)
            target?.let { canvas.drawBitmap(it, null, targetBounds, null) }
        }
        // Only moving ink is cut at the digit edges. Keep the bar, target and glow whole.
        canvas.save()
        canvas.clipRect(rowL, top, rowR, top + laneH)
        for (j in 0 until instCount) {
            if (instEl[j] != R.EL_NOTE) continue
            val a = level(instOp[j]) * hwOp
            if (a <= 0f) continue
            val v = if (instTx[j].isNaN()) 0f else instTx[j]
            val x = barX + dir * travel * v / 1000f
            if (config[R.CFG_HIGHWAY_ZONE] != 0) {
                fill.color = argb(config[R.CFG_ACCENT_RGB], a * 0.3f)
                val r = minOf(laneH * 0.16f, zoneW / 2f) // same radius as the desktop .cue-zone
                canvas.drawRoundRect(x - zoneW / 2f, mid - laneH * 0.32f, x + zoneW / 2f, mid + laneH * 0.32f, r, r, fill)
            }
            drawShape(canvas, x, mid, argb(hw, a))
        }
        canvas.restore()
        if (!idle) {
            rect.set(judgement)
            fill.color = argb(hw, hwOp)
            canvas.drawRoundRect(rect, rect.width() / 2f, rect.width() / 2f, fill)
            if (!seeThrough) canvas.drawRect(if (dir < 0f) rowL else rowR - (rowR - rowL) * 0.14f, top, if (dir < 0f) rowL + (rowR - rowL) * 0.14f else rowR, top + laneH, fade)
        }
        if (accentLevel > 0f && config[R.CFG_ACCENT_LIGHT_BAR] != 0) {
            rect.set(judgement)
            glowRect(canvas, accentLevel, 6f * density)
        }
    }

    private fun drawShape(canvas: Canvas, x: Float, y: Float, color: Int) {
        val paint = if (shapeStroke > 0f) stroke.also { it.strokeWidth = shapeStroke } else fill
        paint.color = color
        canvas.save()
        canvas.translate(x, y)
        canvas.drawPath(shapePath, paint)
        canvas.restore()
    }

    private fun drawAccent(canvas: Canvas) {
        val density = cueDensity
        val style = config[R.CFG_ACCENT_STYLE]
        val accK = config[R.CFG_ACCENT_SIZE] / 100f
        val accOp = pct(R.CFG_ACCENT_OPACITY)
        val acc = config[R.CFG_ACCENT_RGB]
        val ssW = ssR - ssL
        if (!idle && style == R.ACCENT_UNDERLINE) {
            underline(canvas, 0.07f * accK, argb(acc, accOp * 0.28f))
        }
        for (j in 0 until instCount) {
            val a = level(instOp[j]) * accOp
            if (a <= 0f) continue
            when (instEl[j]) {
                R.EL_ACCENT -> {
                    if (style == R.ACCENT_UNDERLINE) {
                        underline(canvas, 0.07f * accK, argb(acc, a))
                    }
                    if (style == R.ACCENT_BOX) {
                        val sw = 2f * density * accK
                        rect.set(ssL - 0.06f * fs + sw / 2f, rowT - 0.08f * fs + sw / 2f, ssL + ssW + 0.06f * fs - sw / 2f, rowB + 0.08f * fs - sw / 2f)
                        stroke.strokeWidth = sw
                        stroke.color = argb(acc, a)
                        canvas.drawRoundRect(rect, 0.08f * fs, 0.08f * fs, stroke)
                    }
                }
                R.EL_READY -> {
                    val sw = 1.5f * density
                    rect.set(ssL - 0.04f * fs + sw / 2f, rowB + 0.03f * fs + sw / 2f, ssR + 0.04f * fs - sw / 2f, rowB + 0.16f * fs - sw / 2f)
                    stroke.strokeWidth = sw
                    stroke.color = argb(acc, a)
                    canvas.drawRoundRect(rect, 0.04f * fs, 0.04f * fs, stroke)
                }
            }
        }
    }

    private fun underline(canvas: Canvas, heightEm: Float, color: Int) {
        // A thick one grows upwards, behind the digits' feet: below it are the offsets, the lane or the edge.
        val top = rowB + minOf(0.06f, 0.14f - heightEm) * fs
        rect.set(ssL - 0.04f * fs, top, ssR + 0.04f * fs, top + heightEm * fs)
        fill.color = color
        canvas.drawRoundRect(rect, 0.04f * fs, 0.04f * fs, fill)
    }

    private fun drawBrackets(canvas: Canvas) {
        val bw = 0.2f * fs * config[R.CFG_BRACKETS_SIZE] / 100f
        val top = rowT + (rowB - rowT) * 0.04f
        val d = bracketTravelEm(config, centis) * fs
        val brOp = pct(R.CFG_BRACKETS_OPACITY)
        stroke.strokeWidth = 0.055f * fs
        stroke.strokeJoin = Paint.Join.MITER
        for (j in 0 until instCount) {
            val el = instEl[j]
            if (el != R.EL_BRACKET && el != R.EL_BRACKET_FLASH) continue
            val flash = el == R.EL_BRACKET_FLASH
            val a = level(instOp[j]) * if (flash) 1f else brOp
            if (a <= 0f) continue
            val v = if (flash || instTx[j].isNaN()) 0f else instTx[j]
            val rgb = if (flash) config[R.CFG_ACCENT_RGB] else config[R.CFG_BRACKETS_RGB]
            stroke.color = argb(rgb, a)
            val shift = d * v / 1000f
            canvas.save()
            canvas.translate(ssL - 0.06f * fs - bw - shift, top)
            canvas.drawPath(bracketL, stroke)
            canvas.restore()
            canvas.save()
            canvas.translate(ssR + 0.06f * fs + shift, top)
            canvas.drawPath(bracketR, stroke)
            canvas.restore()
        }
    }

    private fun ringAt(canvas: Canvas, cx: Float, cy: Float, r: Float, width: Float, a: Float, rgb: Int) {
        stroke.strokeWidth = width
        stroke.color = argb(rgb, a)
        canvas.drawCircle(cx, cy, r, stroke)
    }

    /** The in-window tint: an accent disc with a soft glow (no glow before API 28 under hardware rendering). */
    private fun glowCircle(canvas: Canvas, cx: Float, cy: Float, r: Float, a: Float, blur: Float) {
        glow.color = argb(config[R.CFG_ACCENT_RGB], a)
        if (Build.VERSION.SDK_INT >= 28) glow.setShadowLayer(blur, 0f, 0f, glow.color) else glow.clearShadowLayer()
        canvas.drawCircle(cx, cy, r, glow)
    }

    private fun glowRect(canvas: Canvas, a: Float, blur: Float) {
        glow.color = argb(config[R.CFG_ACCENT_RGB], a)
        if (Build.VERSION.SDK_INT >= 28) glow.setShadowLayer(blur, 0f, 0f, glow.color) else glow.clearShadowLayer()
        canvas.drawRoundRect(rect, rect.width() / 2f, rect.width() / 2f, glow)
    }

    private fun pct(slot: Int): Float = config[slot] / 100f

    companion object {
        private const val MAX_INST = R.PLAN_CAPACITY * R.MAX_COPIES

        /** How far out the brackets start, em: closer without centiseconds, where they pass over nothing. */
        private fun bracketTravelEm(config: IntArray, centis: Boolean): Float = (if (centis) 1.2f else 0.25f) * config[R.CFG_BRACKETS_TRAVEL] / 100f
        private val BATTLE_MS = SessionTimeline.BATTLE_DURATION_MS

        private val CHEVRON_RIGHT = floatArrayOf(0f, 0f, 0.55f, 0f, 1f, 0.5f, 0.55f, 1f, 0f, 1f, 0.45f, 0.5f)
        private val CHEVRON_LEFT = floatArrayOf(0.45f, 0f, 1f, 0f, 0.55f, 0.5f, 1f, 1f, 0.45f, 1f, 0f, 0.5f)
        private val STAR = floatArrayOf(
            0.5f, 0f, 0.61f, 0.35f, 0.98f, 0.35f, 0.68f, 0.57f, 0.79f, 0.91f,
            0.5f, 0.7f, 0.21f, 0.91f, 0.32f, 0.57f, 0.02f, 0.35f, 0.39f, 0.35f,
        )

        /** A plan opacity level (1000 = the aid's own opacity) as 0..1; NaN = not drawn. */
        internal fun level(v: Float): Float = if (v.isNaN()) 0f else (v / 1000f).coerceIn(0f, 1f)

        internal fun scaleOf(v: Float): Float = if (v.isNaN()) 1f else v / 1000f

        internal fun argb(rgb: Int, alpha: Float): Int =
            ((alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt() shl 24) or (rgb and 0xFFFFFF)

        private fun floorMod(a: Double, n: Double): Double = a - floor(a / n) * n

        /**
         * The cue fps cap as a vsync divisor (contracts 13.3): every m-th vsync,
         * `m = ceil(hz / cap - 0.1)`, only when the display is faster than
         * 1.1 x cap and that grid repeats every second within 0.25 ms; else 1.
         */
        fun capDivisor(hz: Float, cueFps: Int): Int {
            if (cueFps <= 0 || hz <= 1.1f * cueFps) return 1
            val m = ceil(hz.toDouble() / cueFps - 0.1).toInt().coerceAtLeast(1)
            val step = m * 1000.0 / hz
            if (abs((1000.0 / step).roundToLong() * step - 1000.0) > 0.25) return 1
            return m
        }

    }
}
